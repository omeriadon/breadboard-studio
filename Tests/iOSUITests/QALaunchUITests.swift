import XCTest

@MainActor
final class QALaunchUITests: QAAppTestCase {
    func testLaunchScreenOffersTheThreeWaysIn() {
        require("New Circuit")
        require("Starter Templates")
        require("Join Network")
    }

    func testLaunchScreenWorksInLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        for title in ["New Circuit", "Starter Templates", "Join Network"] {
            XCTAssertTrue(require(title).isHittable, "\(title) is off screen in landscape")
        }
    }

    func testNoScreenShowsTheWordLAN() {
        require("Join Network")
        XCTAssertFalse(visibleText().contains { $0.range(of: #"\bLAN\b"#, options: .regularExpression) != nil })
        tap("Join Network")
        require("Cancel")
        XCTAssertFalse(visibleText().contains { $0.range(of: #"\bLAN\b"#, options: .regularExpression) != nil })
    }

    func testJoinNetworkCanBeCancelled() {
        tap("Join Network")
        tap("Cancel")
        require("New Circuit")
    }

    func testStarterTemplatesCanBeCancelled() {
        tap("Starter Templates")
        tap("Cancel")
        require("New Circuit")
    }

    func testAccessibilityAuditOfTheLaunchScreen() throws {
        require("New Circuit")
        try app.performAccessibilityAudit()
    }

    func testColdLaunchTime() {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
