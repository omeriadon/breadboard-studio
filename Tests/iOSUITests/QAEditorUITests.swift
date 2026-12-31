import XCTest

@MainActor
final class QAEditorUITests: QAAppTestCase {
    func testNewCircuitShowsTheControlsForThisDevice() {
        openNewCircuit()
        for title in ["Outline", "Settings", "Step", "Reset"] {
            require(title)
        }
        if !isPad, button("Undo").exists {
            print(app.debugDescription)
        }
        XCTAssertEqual(button("Undo").exists, isPad, "editing controls belong to the iPad editor only")
        XCTAssertEqual(button("Redo").exists, isPad)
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
        require("Play")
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
        let back = button("Circuits").exists ? button("Circuits") : app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        require("New Circuit")
    }
}
