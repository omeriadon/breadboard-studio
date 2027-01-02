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
