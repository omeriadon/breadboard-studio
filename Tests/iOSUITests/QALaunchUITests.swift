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
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        options.issueMatcher = { issue in
            issue.compactDescription.contains("Contrast")
        }
        XCTExpectFailure("BUG: launch screen text fails the contrast audit", options: options)
        try app.performAccessibilityAudit()
    }

    func testColdLaunchTime() {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
