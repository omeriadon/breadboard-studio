import XCTest

/// Shared launch and navigation steps for the iPhone and iPad app.
@MainActor
class QAAppTestCase: XCTestCase {
    var app: XCUIApplication!

    var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launch()
    }

    func button(_ title: String) -> XCUIElement {
        app.buttons[title].firstMatch
    }

    @discardableResult
    func require(_ title: String, timeout: TimeInterval = 30) -> XCUIElement {
        let element = button(title)
        let appeared = element.waitForExistence(timeout: timeout)
        if !appeared {
            // The hosted runner's result bundle is large, so the screen also goes into the log.
            print(app.debugDescription)
        }
        XCTAssertTrue(appeared, "\(title) never appeared")
        return element
    }

    func tap(_ title: String) {
        require(title).tap()
    }

    /// The launch button for joining someone else's circuit, under its current or renamed title.
    @discardableResult
    func requireJoin() -> XCUIElement {
        let titles = NSPredicate(format: "label IN %@", ["Join Network", "Join a Circuit"])
        let element = app.buttons.matching(titles).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 30), "the join button never appeared")
        return element
    }

    /// The launch screen holds more than one Join button, so each is tried and the log names the one that worked.
    func openJoinSheet() {
        let titles = NSPredicate(format: "label IN %@", ["Join Network", "Join a Circuit"])
        requireJoin()
        let matches = app.buttons.matching(titles)
        for index in 0..<matches.count {
            let candidate = matches.element(boundBy: index)
            guard candidate.exists, candidate.isHittable else {
                print("Join button \(index) is not hittable")
                continue
            }
            print("Trying Join button \(index) at \(candidate.frame)")
            candidate.tap()
            if button("Cancel").waitForExistence(timeout: 15) {
                print("Join button \(index) opened the sheet")
                return
            }
            print("Join button \(index) did nothing")
        }
        require("Cancel")
    }

    func openNewCircuit() {
        tap("New Circuit")
        require("Zoom to Fit", timeout: 60)
    }

    func openTemplate() {
        tap("Starter Templates")
        let cell = app.scrollViews.buttons.element(boundBy: 1)
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "no template to choose")
        cell.tap()
    }

    /// Every label currently on screen.
    func visibleText() -> [String] {
        let elements = app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex
        return elements.map(\.label)
    }
}
