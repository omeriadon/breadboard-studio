import XCTest

@MainActor
final class QALaunchUITests: QAAppTestCase {
    func testLaunchScreenOffersTheThreeWaysIn() {
        require("New Circuit")
        require("Starter Templates")
        requireJoin()
    }

    func testLaunchScreenWorksInLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        for title in ["New Circuit", "Starter Templates"] {
            XCTAssertTrue(require(title).isHittable, "\(title) is off screen in landscape")
        }
        XCTAssertTrue(requireJoin().isHittable, "the join button is off screen in landscape")
    }

    func testNoScreenShowsTheWordLAN() {
        requireJoin()
        XCTAssertFalse(visibleText().contains { $0.range(of: #"\bLAN\b"#, options: .regularExpression) != nil })
        guard openJoinSheet() else {
            return
        }
        XCTAssertFalse(visibleText().contains { $0.range(of: #"\bLAN\b"#, options: .regularExpression) != nil })
    }

    func testJoinNetworkCanBeCancelled() {
        guard openJoinSheet() else {
            return
        }
        tap("Cancel")
        require("New Circuit")
    }

    func testStarterTemplatesCanBeCancelled() {
        tapOnLaunchScreen("Starter Templates", expecting: "Cancel")
        tap("Cancel")
        require("New Circuit")
    }

    func testAccessibilityAuditOfTheLaunchScreen() throws {
        require("New Circuit")
        try app.performAccessibilityAudit()
    }

    func testOpeningAFileWhileTheAppIsClosedShowsTheCircuit() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ColdOpen.breadboard")
        let circuit = #"{"schemaVersion":1,"title":"ColdOpen","notes":"","breadboards":[],"components":[],"wires":[],"subcircuits":[]}"#
        try Data(circuit.utf8).write(to: file)
        app.terminate()
        app.open(file)
        require("Zoom to Fit", timeout: 60)
    }

    func testColdLaunchTime() {
        // There is no baseline to compare with, so one measured launch is enough to report.
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            XCUIApplication().launch()
        }
    }
}
