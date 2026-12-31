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
    func require(_ title: String, timeout: TimeInterval = 10) -> XCUIElement {
        let element = button(title)
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(title) never appeared")
        return element
    }

    func tap(_ title: String) {
        require(title).tap()
    }

    func openNewCircuit() {
        tap("New Circuit")
        require("Zoom to Fit", timeout: 20)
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
