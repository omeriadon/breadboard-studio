import UIKit
import XCTest

@MainActor
final class ZZDebugUITests: QAAppTestCase {
    private func dump(_ name: String) {
        let image = XCUIScreen.main.screenshot().image
        let size = CGSize(width: image.size.width * 0.5, height: image.size.height * 0.5)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone"
        print("BBSHOT \(device)-\(name) \(small.jpegData(compressionQuality: 0.7)!.base64EncodedString())")
    }

    func testDebugLaunch() {
        require("New Circuit")
        dump("launch-early")
        Thread.sleep(forTimeInterval: 15)
        dump("launch")
    }

    func testDebugListAndWire() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        openNewCircuit()
        let diodes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Diodes")).firstMatch
        diodes.tap()
        Thread.sleep(forTimeInterval: 1)
        let from = diodes.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -260)))
        Thread.sleep(forTimeInterval: 2)
        dump("list-scrolled")
        app.terminate()
        app.launch()
        openNewCircuit()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Power")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DC Power Supply")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        let centre = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.tap()
        Thread.sleep(forTimeInterval: 2)
        button("Wire").tap()
        centre.withOffset(CGVector(dx: 56, dy: -12)).tap()
        Thread.sleep(forTimeInterval: 2)
        dump("wire-start")
        centre.withOffset(CGVector(dx: -56, dy: -12)).tap()
        Thread.sleep(forTimeInterval: 1)
        dump("shorted")
    }
}
