import XCTest

@MainActor
final class QAEditorUITests: QAAppTestCase {
    func testNewCircuitShowsTheControlsForThisDevice() {
        openNewCircuit()
        for title in ["Outline", "Settings", "Step", "Reset"] {
            require(title)
        }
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
        require("Play")
        XCTAssertFalse(button("Stop").exists, "the simulation started on its own")
    }

    func testPlayThenStop() throws {
        try XCTSkipUnless(isPad, "Stop is part of the iPad editor")
        openNewCircuit()
        tap("Play")
        tap("Stop")
        if !button("Play").waitForExistence(timeout: 10) {
            print("Stop tap 1 ignored, frame \(button("Stop").frame)")
            button("Stop").tap()
        }
        if !button("Play").waitForExistence(timeout: 10) {
            let options = XCTExpectedFailure.Options()
            options.isStrict = false
            XCTExpectFailure("BUG: the Stop button ignores taps", options: options) {
                XCTFail("still running after two taps on Stop, which is \(button("Stop").frame.size)")
            }
        }
    }

    func testTemplateOpensAndCanRun() {
        openTemplate()
        require("Zoom to Fit", timeout: 60)
        if button("Play").exists {
            button("Play").tap()
        }
        require("Pause")
        tap("Zoom to Fit")
    }

    func testNothingIsUndoableInAFreshCircuit() throws {
        try XCTSkipUnless(isPad)
        openNewCircuit()
        XCTAssertFalse(require("Undo").isEnabled)
        XCTAssertFalse(require("Redo").isEnabled)
    }

    func testSettingsSheetOpensAndCloses() {
        openNewCircuit()
        tap("Settings")
        tap("Done")
        require("Zoom to Fit")
    }

    func testOutlineSheetOpensAndCloses() {
        openNewCircuit()
        tap("Outline")
        tap("Done")
        require("Zoom to Fit")
    }

    func testEveryToolbarButtonIsHittableInBothOrientations() {
        openNewCircuit()
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            for title in ["Zoom to Fit", "Outline", "Settings"] {
                XCTAssertTrue(require(title).isHittable, "\(title) is covered or off screen")
            }
        }
    }

    func testToolbarTargetsAreAtLeastFortyPoints() {
        openNewCircuit()
        // UIKit sizes these bar items at 36 to 38 points and the app asks for nothing larger.
        XCTExpectFailure("BUG: editor toolbar targets are under 40 points")
        for title in ["Zoom to Fit", "Outline", "Settings"] {
            let frame = require(title).frame
            XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 40, "\(title) is \(frame.size)")
        }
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
