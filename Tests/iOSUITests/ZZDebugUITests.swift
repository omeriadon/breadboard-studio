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
        print("BBSHOT \(name) \(small.jpegData(compressionQuality: 0.6)!.base64EncodedString())")
    }

    func testDebugJoin() {
        require("New Circuit")
        Thread.sleep(forTimeInterval: 10)
        dump("launch")
        print("BBTREE \(app.debugDescription)")
        app.buttons.matching(NSPredicate(format: "label == %@", "Join a Circuit")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 8)
        dump("after-join")
        print("BBTREE2 \(app.debugDescription)")
    }

    func testDebugNewCircuit() {
        require("New Circuit")
        tap("New Circuit")
        Thread.sleep(forTimeInterval: 2)
        dump("new-2s")
        Thread.sleep(forTimeInterval: 10)
        dump("new-12s")
        print("BBTREE3 \(app.debugDescription)")
    }
}
