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
        tap("Zoom to Fit")
        tap("Wire")
        shoot("board-fitted")
        let pending = app.staticTexts["Tap where the wire ends"]
        point(0, 60).tap()
        if !pending.waitForExistence(timeout: 2) {
            shoot("board-zoomed")
            point(0, 60).tap()
        }
        XCTAssertTrue(pending.waitForExistence(timeout: 5), "no hole was picked")
        shoot("board-wire-started")
        // A drag looks around without dropping the wire.
        point(0, 60).press(forDuration: 0.05, thenDragTo: point(-60, 60))
        XCTAssertTrue(pending.exists, "moving the view dropped the wire")
        point(60, 100).tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 5), "the wire never ended")
        XCTAssertTrue(requireOnScreen("Undo").isEnabled, "no wire was added")
        shoot("board-wired")
        // One more by dragging, past the magnifier.
        point(-60, 100).press(forDuration: 0.1, thenDragTo: point(40, 180))
        shoot("board-wired-by-dragging")
        tap("Undo")
        XCTAssertTrue(requireOnScreen("Undo").isEnabled, "the drag added no wire")
        tap("Undo")
        XCTAssertFalse(requireOnScreen("Undo").isEnabled, "more than two wires were added")
    }

    func testEditingControlsFitOnTheSide() {
        openNewCircuit()
        XCUIDevice.shared.orientation = .landscapeLeft
        for title in ["Select", "Wire", "Undo", "Redo", "Simulate", "Zoom to Fit"] {
            XCTAssertTrue(requireOnScreen(title).isHittable, "\(title) is covered or off screen")
        }
        shoot("landscape")
    }

    func testMonitorOnlyHidesEditingAndComesBack() {
        openNewCircuit()
        app.terminate()
        // Without the launch argument, so that the switch itself decides.
        app.launchArguments = []
        app.launch()
        openNewCircuit()
        func setMonitor(_ isOn: Bool) {
            tap("Settings")
            if button("General").waitForExistence(timeout: 3) { tap("General") }
            let toggle = app.switches["Monitor Only"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no Monitor Only switch")
            if (toggle.value as? String == "1") != isOn {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
            shoot("monitor-setting-\(isOn)")
            tap("Close")
        }
        setMonitor(true)
        XCTAssertTrue(button("Wire").waitForNonExistence(timeout: 10), "a monitor still offers tools")
        require("Simulate")
        shoot("monitor")
        setMonitor(false)
        require("Wire")
    }
}
