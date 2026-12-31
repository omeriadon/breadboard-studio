import AppKit
import Testing
@testable import BreadboardStudioApp

@MainActor
struct SymbolAvailabilityTests {
    /// The canvas draws nothing for a symbol that fails to resolve, so the button looks empty.
    @Test(arguments: ["rectangle.compress.vertical", "scissors"])
    func canvasButtonIconsDraw(name: String) {
        let image = StudioTheme.symbol(name, size: 11, weight: .semibold)
        #expect(image.size.width > 0)
        #expect(image.size.height > 0)
    }
}
