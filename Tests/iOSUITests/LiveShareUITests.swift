import XCTest

/// The phone's half of a Live Share check between two real devices. Whoever drives the other
/// device follows the `LIVE_SHARE` lines this prints. It only runs with `LIVE_SHARE=1`.
@MainActor
final class LiveShareUITests: QAAppTestCase {
    /// The circuit the other device has open: one switch, so the middle of the canvas is the switch.
    private static let hosted = "ZZ Share Test"

    override func setUp() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["LIVE_SHARE"] == "1", "needs a second device running the app")
        try await super.setUp()
    }

    /// The join test flips a switch with one tap, which on an editor would select it.
    override var launchArguments: [String] {
        ["-studio.monitorOnly", name.contains("test1") ? "YES" : "NO"]
    }

    private func say(_ step: String) {
        print("LIVE_SHARE \(step)")
        fflush(stdout)
    }

    private func wait(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// iOS asks once before an app may look at the local network.
    private func allowLocalNetwork() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
    }

    private func connectedDevices() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '"))
    }

    func test1JoinsACircuitAndIsRemoved() {
        guard openJoinSheet() else { return }
        allowLocalNetwork()
        XCTAssertTrue(app.staticTexts[Self.hosted].waitForExistence(timeout: 40), "the other device was not found")
        shoot("join-found")
        // Every listed circuit has its own button; take the one beside this title.
        let middle = app.staticTexts[Self.hosted].frame.midY
        let buttons = app.buttons.matching(identifier: "Request to Join").allElementsBoundByIndex
        guard let ask = buttons.min(by: { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }) else {
            return XCTFail("nothing to ask")
        }
        ask.tap()
        say("asked")
        require("Zoom to Fit", timeout: 60)
        wait(4)
        shoot("joined")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        wait(2)
        shoot("switched")
        say("switched")
        wait(15)
        shoot("other-device-edited")

        tap("Live Share")
        XCTAssertTrue(connectedDevices().firstMatch.waitForExistence(timeout: 15), "no device is listed")
        shoot("devices")
        say("remove-me")
        XCTAssertTrue(connectedDevices().firstMatch.waitForNonExistence(timeout: 40), "still listed after removal")
        wait(12)
        shoot("removed")
        XCTAssertFalse(connectedDevices().firstMatch.exists, "a removed device came back")
        tap("Close")
        say("done")
    }

    func test2HostsACircuit() {
        openTemplate()
        require("Zoom to Fit", timeout: 60)
        allowLocalNetwork()
        say("hosting")
        let allow = app.alerts.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 90), "nobody asked to join")
        shoot("asked")
        allow.tap()
        say("allowed")
        wait(20)
        shoot("guest-edited")
        tap("Live Share")
        XCTAssertTrue(connectedDevices().firstMatch.waitForExistence(timeout: 15), "the guest is not listed")
        shoot("guest-listed")
        connectedDevices().firstMatch.tap()
        XCTAssertTrue(connectedDevices().firstMatch.waitForNonExistence(timeout: 15), "the guest was not removed")
        say("removed-guest")
        wait(12)
        XCTAssertFalse(connectedDevices().firstMatch.exists, "a removed guest came back")
        shoot("guest-removed")
        say("done")
    }
}
