import AppKit
import Luminare
import SwiftUI

/// The `⌘,` window: a Luminare sidebar beside one preference pane per tab.
@MainActor
final class SettingsWindowController: NSWindowController {
    init(settings: StudioSettings) {
        WindowCorners.install()
        let window = LuminareCustomCornerRadiusWindow(cornerRadius: WindowCorners.radius) {
            LuminareSettingsView(settings: settings)
        }
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
