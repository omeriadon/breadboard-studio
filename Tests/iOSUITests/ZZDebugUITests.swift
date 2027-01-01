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
        print("BBSHOT \(device)-\(name) \(small.jpegData(compressionQuality: 0.6)!.base64EncodedString())")
    }

    private func buttons() {
        for element in app.buttons.allElementsBoundByIndex.prefix(45) where element.exists {
            print("BBBUTTON \(element.label) \(element.frame) hittable=\(element.isHittable)")
        }
    }

    func testDebugLaunchAndJoin() throws {
        require("New Circuit")
        Thread.sleep(forTimeInterval: 20)
        dump("launch")
        try app.performAccessibilityAudit(for: .contrast) { issue in
            print("BBAUDIT \(issue.compactDescription) | \(issue.element?.label ?? "-") \(issue.element?.frame ?? .zero)")
            return true
        }
        let join = app.buttons.matching(NSPredicate(format: "label == %@", "Join a Circuit"))
            .allElementsBoundByIndex.max(by: { $0.frame.width < $1.frame.width })
        join?.tap()
        Thread.sleep(forTimeInterval: 8)
        dump("after-join")
    }

    func testDebugEditor() {
        openNewCircuit()
        Thread.sleep(forTimeInterval: 5)
        dump("editor")
        buttons()
        if button("Inspector").exists {
            button("Inspector").tap()
            Thread.sleep(forTimeInterval: 2)
            dump("inspector-toggled")
        }
        if button("Settings").exists {
            let settings = button("Settings")
            settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: 0, dy: 21))
                .tap()
            Thread.sleep(forTimeInterval: 4)
            dump("below-settings")
            app.terminate()
        }
    }

    func testDebugSimulate() {
        openNewCircuit()
        Thread.sleep(forTimeInterval: 3)
        button("Simulate").tap()
        Thread.sleep(forTimeInterval: 3)
        dump("simulate")
        let speed = button("Simulation Speed")
        print("BBBUTTON speed exists=\(speed.exists) \(speed.exists ? speed.frame : .zero)")
        guard speed.exists else { return buttons() }
        speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: 0, dy: -120)))
        Thread.sleep(forTimeInterval: 2)
        print("BBBUTTON speed after drag \(speed.value as? String ?? "-")")
        dump("speed-dragged")
        speed.tap()
        Thread.sleep(forTimeInterval: 2)
        dump("speed-menu")
    }
}
