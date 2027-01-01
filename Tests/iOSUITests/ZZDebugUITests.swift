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

    private func buttons() {
        for element in app.buttons.allElementsBoundByIndex.prefix(40) where element.exists {
            print("BBBUTTON \(element.label) \(element.frame) hittable=\(element.isHittable)")
        }
    }

    func testDebugJoin() {
        require("New Circuit")
        Thread.sleep(forTimeInterval: 25)
        dump("launch")
        buttons()
        let more = app.buttons.matching(NSPredicate(format: "label IN %@", ["More", "Overflow"])).firstMatch
        let visible = app.buttons.matching(NSPredicate(format: "label == %@", "Join a Circuit"))
            .allElementsBoundByIndex.last(where: { $0.isHittable })
        if let visible, visible.frame.minY > 200 {
            visible.tap()
        } else if more.exists {
            more.tap()
            Thread.sleep(forTimeInterval: 5)
            dump("more")
            buttons()
            button("Join a Circuit").tap()
        }
        Thread.sleep(forTimeInterval: 10)
        dump("after-join")
        buttons()
    }

    func testDebugAudit() throws {
        require("New Circuit")
        Thread.sleep(forTimeInterval: 20)
        try app.performAccessibilityAudit(for: .contrast) { issue in
            print("BBAUDIT \(issue.compactDescription) | \(issue.detailedDescription) | \(issue.element?.label ?? "-") \(issue.element?.frame ?? .zero)")
            return true
        }
    }

    func testDebugEditor() {
        require("New Circuit")
        Thread.sleep(forTimeInterval: 20)
        tap("New Circuit")
        _ = button("Zoom to Fit").waitForExistence(timeout: 90)
        Thread.sleep(forTimeInterval: 5)
        dump("editor")
        buttons()
    }
}
