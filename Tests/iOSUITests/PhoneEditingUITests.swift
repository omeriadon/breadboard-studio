import XCTest

/// Building a circuit by touch alone, on whatever size of window the device has.
@MainActor
final class PhoneEditingUITests: QAAppTestCase {
    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(isPad ? "ipad" : "iphone")-edit-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
        waitForClearScreen()
        return app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).withOffset(CGVector(dx: dx, dy: dy))
    }

    private func choosePart(_ name: String) {
        if !isPad { tap("Add Part") } else if !button("Components").exists { tap("Library") }
        let search = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Search'")).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15), "no part search")
        search.tap()
        search.typeText("\(name)\n")
        let part = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
        XCTAssertTrue(part.waitForExistence(timeout: 15), "\(name) is not listed")
        waitForClearScreen()
        part.tap()
        XCTAssertTrue(app.staticTexts["Tap the canvas to place"].waitForExistence(timeout: 10), "nothing to place")
    }

    func testBuildsACircuitByTouch() {
        openNewCircuit()
        shoot("empty")
        choosePart("Resistor")
        shoot("placing")
        point(0, 0).tap()
        XCTAssertTrue(requireOnScreen("Undo").isEnabled, "the part was not placed")
        // A placed part is already selected.
        for title in ["Rotate", "Flip", "Duplicate", "Delete"] {
            XCTAssertTrue(requireOnScreen(title).isHittable, "\(title) is covered or off screen")
        }
        shoot("selected")
        tap("Duplicate")
        tap("Zoom to Fit")
        shoot("duplicated")
        tap("Delete")
        XCTAssertTrue(button("Delete").waitForNonExistence(timeout: 5), "the copy is still selected")
        tap("Undo")
        XCTAssertTrue(requireOnScreen("Redo").isEnabled, "nothing to redo after an undo")
        tap("Redo")
        tap("Wire")
        shoot("wire-tool")
    }

    /// A whole breadboard on a phone has holes too small to pick, so the first tap moves in.
    func testWiresTwoHolesOfABreadboard() {
        openTemplate()
        requireOnScreen("Wire", timeout: 60)
        // Beside an open sidebar the board is not in the middle of the screen.
        if isPad, requireOnScreen("Library").isSelected { tap("Library") }
        tap("Zoom to Fit")
        tap("Wire")
        shoot("board-fitted")
        let pending = app.staticTexts["Tap where the wire ends"]
        // Where the board lies depends on the screen, so look down it for a hole. On a small
        // screen the first tap only moves in.
        let rows: [CGFloat] = [0, 30, 60, 90, 120, 150, 180]
        let places: [CGPoint] = rows.flatMap { [CGPoint(x: 0, y: $0), CGPoint(x: -40, y: $0)] }
        let start = places.first { (place: CGPoint) -> Bool in
            point(place.x, place.y).tap()
            return pending.waitForExistence(timeout: 1.5)
        }
        guard let start else { return XCTFail("no hole was picked") }
        shoot("board-wire-started")
        // A drag looks around without dropping the wire.
        point(start.x, start.y).press(forDuration: 0.05, thenDragTo: point(start.x - 60, start.y))
        XCTAssertTrue(pending.exists, "moving the view dropped the wire")
        point(start.x + 60, start.y).tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 5), "the wire never ended")
        XCTAssertTrue(requireOnScreen("Undo").isEnabled, "no wire was added")
        shoot("board-wired")
        tap("Undo")
        XCTAssertFalse(requireOnScreen("Undo").isEnabled, "more than one wire was added")
        // And by dragging, past the magnifier, from the hole that was just wired.
        point(start.x, start.y).press(forDuration: 0.1, thenDragTo: point(start.x + 70, start.y))
        XCTAssertTrue(requireOnScreen("Undo").isEnabled, "the drag added no wire")
        shoot("board-wired-by-dragging")
        if #unavailable(iOS 18.0) {
            XCTAssertTrue(requireOnScreen("Circuits").isHittable, "the way back went missing after an edit")
        }
    }

    func testEditingControlsFitOnTheSide() {
        openNewCircuit()
        XCUIDevice.shared.orientation = .landscapeLeft
        for title in ["Select", "Wire", "Undo", "Redo", "Simulate", "Zoom to Fit"] {
            XCTAssertTrue(requireOnScreen(title).isHittable, "\(title) is covered or off screen")
        }
        shoot("landscape")
    }

    func testMonitorHidesEditingUntilEditIsChosen() {
        // The launch argument would hold the mode where it is.
        app.terminate()
        app.launchArguments = []
        app.launch()
        openNewCircuit()
        tap("Monitor")
        addTeardownBlock { @MainActor in
            // Left on, it would open every later circuit as a monitor.
            if self.app.state == .runningForeground, self.button("Edit").exists { self.button("Edit").tap() }
        }
        XCTAssertTrue(requireOnScreen("Monitor").isSelected, "Monitor is not the chosen mode")
        XCTAssertTrue(app.staticTexts["Switch to Edit to add parts."].exists, "still offering parts")
        XCTAssertTrue(button("Wire").waitForNonExistence(timeout: 10), "a monitor still offers tools")
        // Monitoring starts the circuit by itself.
        require("Pause")
        for title in ["Edit", "Simulate", "Monitor", "Pause", "Scope", "Meter"] {
            XCTAssertTrue(requireOnScreen(title).isHittable, "\(title) is covered or off screen")
        }
        shoot("monitor")
        tap("Simulate")
        require("Step")
        tap("Edit")
        XCTAssertTrue(requireOnScreen("Wire").isHittable, "the tools never came back")
        shoot("monitor-left")
    }
}
