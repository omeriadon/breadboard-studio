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
    func openJoinSheet() -> Bool {
        let titles = NSPredicate(format: "label IN %@", ["Join Network", "Join a Circuit"])
        requireJoin()
        let matches = app.buttons.matching(titles)
        // The file browser under the launch screen loads late and brings its own Join button.
        _ = button("Cancel").waitForExistence(timeout: 10)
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
                return true
            }
            print("Join button \(index) did nothing")
        }
        XCTFail("no Join button opened the sheet")
        return false
    }

    /// A slow hosted simulator can drop a tap while the file browser is still loading, so it waits and retries.
    func tapOnLaunchScreen(_ title: String, expecting next: String) {
        // The browser draws its Recents title late, and not as a button on every system.
        let recents = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Recents"))
        _ = recents.firstMatch.waitForExistence(timeout: 10)
        tap(title)
        for _ in 0..<2 {
            if button(next).waitForExistence(timeout: 30) { return }
            guard button(title).isHittable else { break }
            print("\(title) tap ignored, tapping again")
            button(title).tap()
        }
        require(next, timeout: 60)
    }

    func openNewCircuit() {
        tapOnLaunchScreen("New Circuit", expecting: "Zoom to Fit")
    }

    func openTemplate() {
        tapOnLaunchScreen("Starter Templates", expecting: "Cancel")
        // Matched by name, because the category chips are also buttons in a scroll view.
        let template = NSPredicate(format: "label BEGINSWITH %@", "Breadboard LED & Switch")
        let cell = app.buttons.matching(template).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 30), "no template to choose")
        cell.tap()
    }

    /// Every label currently on screen.
    func visibleText() -> [String] {
        // One snapshot of the whole screen, because elements come and go while the
        // file browser loads and asking for them one at a time then fails.
        guard let snapshot = try? app.snapshot() else {
            XCTFail("the screen could not be read")
            return []
        }
        func labels(in element: any XCUIElementSnapshot) -> [String] {
            let own = element.elementType == .staticText || element.elementType == .button
            return (own ? [element.label] : []) + element.children.flatMap(labels)
        }
        return labels(in: snapshot)
    }
}
