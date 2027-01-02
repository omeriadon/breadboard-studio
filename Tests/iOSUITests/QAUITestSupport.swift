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
        app.launchArguments = launchArguments
        app.launch()
    }

    /// Settings a test starts with, which last only as long as the app runs.
    var launchArguments: [String] { ["-studio.monitorOnly", "NO"] }

    /// Before iOS 18 the app opens on the file browser, with one button for every new circuit.
    var hasLaunchScreen: Bool {
        if #available(iOS 18.0, *) { true } else { false }
    }

    /// Whether the app is showing the circuits to choose from.
    func requireLaunchScreen() {
        if hasLaunchScreen {
            require("New Circuit")
        } else {
            let appeared = legacyCreateButton.waitForExistence(timeout: 30)
            if !appeared { print(app.debugDescription) }
            XCTAssertTrue(appeared, "the file browser never appeared")
        }
    }

    /// The simulator lists the browser twice, once at a third of its size where nothing can be tapped.
    private var legacyCreateButton: XCUIElement {
        let buttons = app.buttons.matching(identifier: "FullDocumentManagerViewControllerNavigationBarCreateButtonIdentifier")
        return buttons.allElementsBoundByIndex.first { $0.isHittable } ?? buttons.firstMatch
    }

    private func createFromBrowser(_ choice: String, expecting next: String) {
        requireLaunchScreen()
        legacyCreateButton.tap()
        tap(choice)
        require(next, timeout: 60)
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
        let element = requireOnScreen(title)
        waitForClearScreen()
        element.tap()
    }

    /// A notification banner covers the top of the screen, and a tap on it opens someone's messages.
    func waitForClearScreen() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.otherElements["NotificationShortLookView"].firstMatch
        if banner.exists { _ = banner.waitForNonExistence(timeout: 15) }
        XCTAssertFalse(banner.exists, "a notification is in the way")
        XCTAssertEqual(app.state, .runningForeground, "another app is in front")
    }

    /// The button a finger can reach: the invisible ones behind keyboard shortcuts answer to the
    /// same names.
    @discardableResult
    func requireOnScreen(_ title: String, timeout: TimeInterval = 30) -> XCUIElement {
        let first = require(title, timeout: timeout)
        if first.isHittable { return first }
        let matches = app.buttons.matching(identifier: title).allElementsBoundByIndex
            + app.buttons.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
        return matches.first { $0.isHittable } ?? first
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

    /// The launch buttons appear before the file browser behind them can answer, and a tap
    /// that arrives early leaves them ignoring every later one until the app is opened again.
    func tapOnLaunchScreen(_ title: String, expecting next: String) {
        for attempt in 0..<3 {
            require(title)
            // No element says when the browser is ready, so a slow machine is given longer each time.
            Thread.sleep(forTimeInterval: 8 + Double(attempt) * 10)
            tap(title)
            if button(next).waitForExistence(timeout: 30) { return }
            guard attempt < 2, button(title).isHittable else { break }
            print("\(title) tap ignored, opening the app again")
            app.terminate()
            app.launch()
        }
        require(next, timeout: 60)
    }

    func openNewCircuit() {
        guard hasLaunchScreen else { return createFromBrowser("Blank Circuit", expecting: "Zoom to Fit") }
        tapOnLaunchScreen("New Circuit", expecting: "Zoom to Fit")
    }

    func openTemplatePicker() {
        if hasLaunchScreen {
            tapOnLaunchScreen("Starter Templates", expecting: "Cancel")
        } else {
            createFromBrowser("Starter Templates", expecting: "Cancel")
        }
    }

    func openTemplate() {
        openTemplatePicker()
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
