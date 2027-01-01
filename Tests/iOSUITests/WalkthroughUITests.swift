import XCTest

/// A newcomer's path from nothing to a running circuit, photographed at every step.
@MainActor
final class WalkthroughUITests: QAAppTestCase {
    private var step = 0
    private var folder: String {
        "/tmp/walkthrough/\(isPad ? "ipad" : "iphone")"
    }

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    private func shot(_ name: String) {
        step += 1
        _ = app.wait(for: .unknown, timeout: 2)
        let prefix = String(format: "%@/%@-%02d-%@", folder, testTag, step, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(prefix).png"))
        try? app.debugDescription.write(toFile: "\(prefix).txt", atomically: true, encoding: .utf8)
    }

    private var testTag = "a"

    private func tapIfThere(_ title: String, timeout: TimeInterval = 10) -> Bool {
        let element = button(title)
        guard element.waitForExistence(timeout: timeout), element.isHittable else {
            print("WALK missing or not hittable: \(title)")
            return false
        }
        element.tap()
        return true
    }

    /// A point on the screen, in canvas grid squares from the centre.
    private func grid(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: x * 24, dy: y * 24))
    }

    private func place(_ name: String, x: Double, y: Double) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if !(row.waitForExistence(timeout: 3) && row.isHittable) {
            let closed = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "collapsed"))
            for title in closed.allElementsBoundByIndex.map(\.label) {
                if row.exists && row.isHittable { break }
                button(title).tap()
            }
        }
        var swipes = 0
        while !(row.exists && row.isHittable) && swipes < 8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)))
            swipes += 1
        }
        guard row.exists && row.isHittable else {
            print("WALK could not find part: \(name)")
            shot("missing-part")
            return
        }
        row.tap()
        shot("armed")
        grid(x, y).tap()
        shot("placed")
    }

    func testBlankFileToRunningCircuit() {
        testTag = "build"
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        shot("launch")
        _ = button("Recents").waitForExistence(timeout: 20)
        _ = tapIfThere("New Circuit", timeout: 30)
        _ = button("Zoom to Fit").waitForExistence(timeout: 60)
        shot("blank")
        guard isPad else {
            _ = tapIfThere("Panels")
            shot("panels")
            return
        }
        place("DC Power Supply", x: -4, y: -2)
        place("Resistor", x: 3, y: -2)
        place("Red LED", x: 3, y: 3)
        place("Ground", x: -4, y: 3)
        shot("all-placed")
        _ = tapIfThere("Wire")
        shot("wire-tool")
        let wires: [((Double, Double), (Double, Double))] = [
            ((-2, -2), (1, -2)),
            ((5, -2), (2, 3)),
            ((5, 3), (-6, -2)),
            ((-6, -2), (-4, 2))
        ]
        for (from, to) in wires {
            grid(from.0, from.1).tap()
            shot("wire-started")
            grid(to.0, to.1).tap()
            shot("wire-ended")
        }
        _ = tapIfThere("Select")
        _ = tapIfThere("Simulate")
        shot("simulate-mode")
        _ = tapIfThere("Play")
        shot("running")
        grid(3, -2).tap()
        shot("resistor-selected")
    }

    func testTemplateToRunning() {
        testTag = "template"
        _ = button("Recents").waitForExistence(timeout: 20)
        _ = tapIfThere("Starter Templates", timeout: 30)
        shot("templates")
        let template = NSPredicate(format: "label BEGINSWITH %@", "Breadboard LED & Switch")
        let cell = app.buttons.matching(template).firstMatch
        if cell.waitForExistence(timeout: 20) {
            cell.tap()
        }
        _ = button("Zoom to Fit").waitForExistence(timeout: 60)
        shot("opened")
        if !button("Pause").exists {
            if !button("Play").exists {
                _ = tapIfThere("Simulate")
            }
            _ = tapIfThere("Play")
        }
        shot("running")
        _ = tapIfThere(isPad ? "Library" : "Panels")
        shot("panels")
    }
}
