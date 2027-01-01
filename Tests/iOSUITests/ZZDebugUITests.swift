import UIKit
import XCTest

@MainActor
final class ZZDebugUITests: QAAppTestCase {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func dump(_ name: String) {
        Thread.sleep(forTimeInterval: 2)
        let image = XCUIScreen.main.screenshot().image
        let size = CGSize(width: image.size.width * 0.5, height: image.size.height * 0.5)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let device = pad ? "pad" : "phone"
        print("BBSHOT \(device)-\(name) \(small.jpegData(compressionQuality: 0.7)!.base64EncodedString())")
        print("ZZTREE \(device)-\(name) \(app.debugDescription)")
    }

    private func tapIfThere(_ title: String) -> Bool {
        let element = button(title)
        guard element.waitForExistence(timeout: 5), element.isHittable else {
            print("ZZ no \(title)")
            return false
        }
        element.tap()
        return true
    }

    func testDebugShort() throws {
        try XCTSkipUnless(pad)
        openNewCircuit()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Power")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DC Power Supply")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        let centre = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.tap()
        Thread.sleep(forTimeInterval: 2)
        button("Wire").tap()
        let banner = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "TAP", "shorted"))
        centre.withOffset(CGVector(dx: 36, dy: -12)).tap()
        print("ZZ first: \(banner.allElementsBoundByIndex.map(\.label))")
        Thread.sleep(forTimeInterval: 2)
        centre.withOffset(CGVector(dx: -52, dy: -12)).tap()
        print("ZZ second: \(banner.allElementsBoundByIndex.map(\.label))")
        let warning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "shorted")).firstMatch
        print("ZZ warning exists: \(warning.waitForExistence(timeout: 2))")
        dump("shorted")
        Thread.sleep(forTimeInterval: 5)
        button("Select").tap()
        centre.press(forDuration: 0.2, thenDragTo: centre.withOffset(CGVector(dx: 0, dy: 200)))
        Thread.sleep(forTimeInterval: 2)
        print("ZZ undo enabled: \(app.buttons["Undo"].firstMatch.isEnabled)")
        dump("after-move")
        app.buttons["Inspector"].firstMatch.tap()
        dump("inspector-after")
    }
}
