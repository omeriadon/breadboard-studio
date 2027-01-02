import XCTest

@MainActor
final class QALaunchUITests: QAAppTestCase {
    func testLaunchScreenOffersTheThreeWaysIn() throws {
        try XCTSkipUnless(hasLaunchScreen, "before iOS 18 the app opens on the file browser")
        require("New Circuit")
        require("Starter Templates")
        requireJoin()
    }

    func testLaunchScreenWorksInLandscape() throws {
        try XCTSkipUnless(hasLaunchScreen, "before iOS 18 the app opens on the file browser")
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
        requireLaunchScreen()
    }

    func testStarterTemplatesCanBeCancelled() {
        openTemplatePicker()
        tap("Cancel")
        requireLaunchScreen()
    }

    func testAccessibilityAuditOfTheLaunchScreen() throws {
        try XCTSkipUnless(hasLaunchScreen, "before iOS 18 this is the system's file browser")
        requireLaunchScreen()
        try app.performAccessibilityAudit()
    }

    func testOpeningAFileWhileTheAppIsClosedShowsTheCircuit() throws {
        guard #available(iOS 18.0, *) else {
            // There `open` starts the app without the file, so open one as a person would.
            openNewCircuit()
            app.terminate()
            let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
            files.launch()
            let circuits = files.cells.matching(NSPredicate(format: "identifier CONTAINS 'breadboard'"))
            if !circuits.firstMatch.waitForExistence(timeout: 20) {
                files.tabBars.buttons["Recents"].firstMatch.tap()
            }
            XCTAssertTrue(circuits.firstMatch.waitForExistence(timeout: 30), "Files shows no circuit")
            let circuit = circuits.allElementsBoundByIndex.first { $0.isHittable }
            try XCTUnwrap(circuit, "no circuit in Files can be tapped").tap()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "Files did not open the app")
            require("Zoom to Fit", timeout: 60)
            return
        }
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
